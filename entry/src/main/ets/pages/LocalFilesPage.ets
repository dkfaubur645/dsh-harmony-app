/**
 * 本地文件页（1.2.0，对齐安卓 1.1.15 LocalFilesScreen，鸿蒙按沙箱口径实现）：
 *  - 浏览 App 沙箱：本地工作区（filesDir/local）、应用文件、应用缓存；
 *  - 文本文件直接编辑保存；新建文本文件 / 文件夹、重命名、删除；
 *  - 从手机导入（系统文件选择器拷进当前目录）、导出到手机（系统保存面板）；
 *  - 与宿主互传：上传走现有分片上传（uploadFileToDir 到所选工作区目录），从宿主下载走 readFile 写进当前目录。
 * 鸿蒙没有安卓 OpenDocumentTree 那种「持久授权任意目录」，这一项用导入 / 导出代替（见 RELEASE_NOTES）。
 * 未配对时本地操作照常可用，只有与宿主互传不可用。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import fs from '@ohos.file.fs';
import { picker } from '@kit.CoreFileKit';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import { FileBytes, WorkspaceItem } from '../common/Models';
import { pickDocumentFile, PickedFile } from '../common/MediaPick';
import {
  existsLocal, joinPath, listLocal, LocalNode, LocalRoot, localRoots, mkdirLocal, parentOf, readLocalBytes,
  readLocalText, removeLocal, renameLocal, uniqueLocalPath, validLocalName, writeLocalBytes, writeLocalText
} from '../common/LocalFs';
import { devErrText, isProbablyTextName, joinParts, pickWorkspaceId, workspacePathOf } from '../common/Devtools';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { baseName, formatSize, formatTime } from '../common/Util';
import { T, TF } from '../common/I18n';
import { EmptyState, InfoBanner, PageHeader, SectionTitle } from '../components/Ui';
import { WsChips } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

interface LocalFilesParams {
  dir?: string;
}

const EDIT_MAX_BYTES: number = 2 * 1024 * 1024;
const PANEL_NONE: string = '';
const PANEL_NEW_FILE: string = 'newfile';
const PANEL_NEW_DIR: string = 'newdir';
const PANEL_RENAME: string = 'rename';
const PANEL_DOWNLOAD: string = 'download';
const PANEL_UPLOAD: string = 'upload';
const PANEL_ACTIONS: string = 'actions';

@Entry
@Component
struct LocalFilesPage {
  @State showDrawer: boolean = false;
  @State roots: LocalRoot[] = [];
  @State rootPath: string = '';
  @State dir: string = '';
  @State nodes: LocalNode[] = [];
  @State errorText: string = '';
  @State busyText: string = '';
  @State panel: string = PANEL_NONE;
  @State target: LocalNode | null = null;
  @State inputText: string = '';
  @State subText: string = '';
  // 编辑器
  @State editing: LocalNode | null = null;
  @State editText: string = '';
  @State dirty: boolean = false;
  // 宿主
  @State paired: boolean = false;
  @State workspaces: WorkspaceItem[] = [];
  @State wsId: string = '';
  private client: ApiClient | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    this.roots = localRoots(this.ctx());
    this.rootPath = this.roots[0].path;
    const params = router.getParams() as LocalFilesParams;
    const want: string = params && params.dir ? params.dir : '';
    let start: string = this.rootPath;
    if (want) {
      for (const r of this.roots) {
        if (want === r.path || want.startsWith(r.path + '/')) {
          this.rootPath = r.path;
          start = want;
          break;
        }
      }
    }
    this.open(start);
    this.client = await openClient(this.ctx());
    this.paired = this.client !== null;
  }

  onBackPress(): boolean {
    if (this.editing !== null) {
      this.editing = null;
      return true;
    }
    if (this.panel) {
      this.panel = PANEL_NONE;
      return true;
    }
    if (this.dir !== this.rootPath) {
      this.open(parentOf(this.dir));
      return true;
    }
    return false;
  }

  private open(dir: string): void {
    this.dir = dir;
    this.reload();
  }

  private reload(): void {
    try {
      this.nodes = listLocal(this.dir);
      this.errorText = '';
    } catch (e) {
      this.nodes = [];
      this.errorText = TF('lf_list_failed', (e as Error).message);
    }
  }

  private relDir(): string {
    const root: LocalRoot | undefined = this.roots.find((r: LocalRoot) => r.path === this.rootPath);
    const label: string = root !== undefined ? T(root.labelKey) : '';
    return label + (this.dir.length > this.rootPath.length ? this.dir.substring(this.rootPath.length) : '');
  }

  private tap(n: LocalNode): void {
    if (n.isDir) {
      this.open(n.path);
      return;
    }
    if (n.size > EDIT_MAX_BYTES) {
      promptAction.showToast({ message: TF('lf_too_big', formatSize(n.size)) });
      this.openActions(n);
      return;
    }
    let text: string | null = null;
    try {
      text = readLocalText(n.path, EDIT_MAX_BYTES);
    } catch (e) {
      text = null;
    }
    if (text === null) {
      promptAction.showToast({ message: T('lf_binary') });
      this.openActions(n);
      return;
    }
    this.editing = n;
    this.editText = text;
    this.dirty = false;
  }

  private openActions(n: LocalNode): void {
    this.target = n;
    this.panel = PANEL_ACTIONS;
  }

  private saveEdit(): void {
    if (this.editing === null) {
      return;
    }
    try {
      writeLocalText(this.editing.path, this.editText);
      this.dirty = false;
      promptAction.showToast({ message: T('lf_saved') });
      this.reload();
    } catch (e) {
      promptAction.showToast({ message: TF('lf_op_failed', (e as Error).message) });
    }
  }

  private submitPanel(): void {
    const name: string = this.inputText.trim();
    if (this.panel === PANEL_DOWNLOAD) {
      void this.downloadFromHost(this.inputText.trim());
      return;
    }
    if (this.panel === PANEL_UPLOAD) {
      void this.uploadToHost();
      return;
    }
    if (!validLocalName(name)) {
      promptAction.showToast({ message: T('lf_bad_name') });
      return;
    }
    try {
      if (this.panel === PANEL_NEW_FILE) {
        const p: string = joinPath(this.dir, name);
        if (existsLocal(p)) {
          promptAction.showToast({ message: T('lf_exists') });
          return;
        }
        writeLocalText(p, '');
        this.panel = PANEL_NONE;
        this.reload();
        this.tap({ name: name, path: p, isDir: false, size: 0, mtime: Date.now() });
        return;
      }
      if (this.panel === PANEL_NEW_DIR) {
        const p: string = joinPath(this.dir, name);
        if (existsLocal(p)) {
          promptAction.showToast({ message: T('lf_exists') });
          return;
        }
        mkdirLocal(p);
      } else if (this.panel === PANEL_RENAME && this.target !== null) {
        if (existsLocal(joinPath(parentOf(this.target.path), name))) {
          promptAction.showToast({ message: T('lf_exists') });
          return;
        }
        renameLocal(this.target, name);
      }
      this.panel = PANEL_NONE;
      this.reload();
    } catch (e) {
      promptAction.showToast({ message: TF('lf_op_failed', (e as Error).message) });
    }
  }

  async remove(n: LocalNode): Promise<void> {
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('lf_delete_title'),
        message: TF(n.isDir ? 'lf_delete_dir_msg' : 'lf_delete_msg', n.name),
        buttons: [{ text: T('cancel'), color: '#7A7D83' }, { text: T('delete'), color: '#B3261E' }]
      });
      ok = res.index === 1;
    } catch (e) {
      ok = false;
    }
    if (!ok) {
      return;
    }
    try {
      removeLocal(n);
      this.panel = PANEL_NONE;
      this.reload();
    } catch (e) {
      promptAction.showToast({ message: TF('lf_op_failed', (e as Error).message) });
    }
  }

  async importFromPhone(): Promise<void> {
    let picked: PickedFile | null = null;
    try {
      picked = await pickDocumentFile(this.ctx());
    } catch (e) {
      promptAction.showToast({ message: T('couldn_t_open_the_file_picker') });
      return;
    }
    if (picked === null) {
      return;
    }
    try {
      const p: string = uniqueLocalPath(this.dir, picked.name);
      writeLocalBytes(p, picked.bytes);
      promptAction.showToast({ message: TF('lf_imported', baseName(p)) });
      this.reload();
    } catch (e) {
      promptAction.showToast({ message: TF('lf_op_failed', (e as Error).message) });
    }
  }

  async exportToPhone(n: LocalNode): Promise<void> {
    try {
      const bytes: Uint8Array = readLocalBytes(n.path, 256 * 1024 * 1024);
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [n.name];
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(this.ctx());
      const uris: string[] = await documentPicker.save(options);
      if (!uris || uris.length === 0) {
        promptAction.showToast({ message: T('cancelled') });
        return;
      }
      const file: fs.File = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer);
      } finally {
        fs.closeSync(file);
      }
      this.panel = PANEL_NONE;
      promptAction.showToast({ message: TF('lf_exported', n.name) });
    } catch (e) {
      promptAction.showToast({ message: TF('lf_op_failed', (e as Error).message) });
    }
  }

  async openHostPanel(kind: string, n: LocalNode | null): Promise<void> {
    if (!this.client) {
      promptAction.showToast({ message: T('lf_need_pair') });
      return;
    }
    this.target = n;
    this.inputText = '';
    this.subText = '';
    this.panel = kind;
    if (kind === PANEL_UPLOAD && this.workspaces.length === 0) {
      try {
        this.workspaces = await this.client.getWorkspaces(false);
        this.wsId = pickWorkspaceId(this.workspaces, this.wsId);
      } catch (e) {
        promptAction.showToast({ message: devErrText(e as Object) });
      }
    }
  }

  async uploadToHost(): Promise<void> {
    const n: LocalNode | null = this.target;
    if (!this.client || n === null || n.isDir || this.busyText) {
      return;
    }
    const base: string = workspacePathOf(this.workspaces, this.wsId);
    if (!base) {
      promptAction.showToast({ message: T('dev_no_workspace') });
      return;
    }
    const sub: string = this.subText.trim().replace(new RegExp('^[/\\\\]+|[/\\\\]+$', 'g'), '');
    const dest: string = sub ? base.replace(new RegExp('[/\\\\]+$'), '') + '/' + sub : base;
    this.busyText = TF('uploading_2', n.name);
    try {
      const bytes: Uint8Array = readLocalBytes(n.path, 64 * 1024 * 1024);
      const r = await this.client.uploadFileToDir(n.name, bytes, dest, (sent: number, total: number) => {
        this.busyText = TF('uploading', n.name, formatSize(sent), formatSize(total));
      });
      this.panel = PANEL_NONE;
      promptAction.showToast({ message: TF('lf_uploaded_to', r.path ? r.path : joinPath(dest, n.name)) });
    } catch (e) {
      promptAction.showToast({ message: TF('lf_upload_failed', devErrText(e as Object)) });
    } finally {
      this.busyText = '';
    }
  }

  async downloadFromHost(hostPath: string): Promise<void> {
    if (!this.client || !hostPath || this.busyText) {
      return;
    }
    this.busyText = TF('lf_downloading', baseName(hostPath));
    try {
      const f: FileBytes = await this.client.readFile(hostPath, '', 256 * 1024 * 1024);
      const p: string = uniqueLocalPath(this.dir, baseName(hostPath) || 'download');
      writeLocalBytes(p, f.bytes);
      this.panel = PANEL_NONE;
      this.reload();
      promptAction.showToast({
        message: f.truncated ? TF('lf_downloaded_truncated', baseName(p), formatSize(f.bytes.length)) :
          TF('lf_downloaded', baseName(p), formatSize(f.bytes.length))
      });
    } catch (e) {
      promptAction.showToast({ message: TF('lf_download_failed', devErrText(e as Object)) });
    } finally {
      this.busyText = '';
    }
  }

  @Builder
  nodeRow(n: LocalNode) {
    Row() {
      Text(n.isDir ? '▸' : (isProbablyTextName(n.name) ? '≡' : '◇'))
        .fontSize(16)
        .fontColor($r('app.color.accent'))
        .width(32)
        .height(32)
        .textAlign(TextAlign.Center)
        .borderRadius(8)
        .backgroundColor($r('app.color.accent_surface'))
      Column() {
        Text(n.name).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(joinParts([n.isDir ? '' : formatSize(n.size), n.mtime > 0 ? formatTime(n.mtime) : '']))
          .fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: Space.M })
      Text('⋯').fontSize(18).fontColor($r('app.color.text_secondary')).width(40).height(40).textAlign(TextAlign.Center)
        .onClick(() => {
          this.openActions(n);
        })
    }
    .width('100%')
    .height(Size.ROW_DOUBLE)
    .padding({ left: Space.PAGE, right: Space.S })
    .onClick(() => {
      this.tap(n);
    })
  }

  @Builder
  actionLink(label: string, danger: boolean, act: () => void) {
    Text(label)
      .fontSize(FontSize.ROW)
      .fontColor(danger ? $r('app.color.danger') : $r('app.color.text_primary'))
      .width('100%')
      .height(Size.ROW)
      .onClick(() => {
        act();
      })
  }

  @Builder
  sheet() {
    Column() {
      Column() {
        if (this.panel === PANEL_ACTIONS && this.target !== null) {
          Text(this.target.name).fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary')).width('100%').maxLines(1)
          if (!this.target.isDir) {
            this.actionLink(T('lf_edit_text'), false, () => {
              const n: LocalNode | null = this.target;
              this.panel = PANEL_NONE;
              if (n !== null) {
                this.tap(n);
              }
            })
            this.actionLink(T('lf_export'), false, () => {
              if (this.target !== null) {
                void this.exportToPhone(this.target);
              }
            })
            this.actionLink(T('lf_upload'), false, () => {
              void this.openHostPanel(PANEL_UPLOAD, this.target);
            })
          } else {
            this.actionLink(T('lf_search_here'), false, () => {
              const n: LocalNode | null = this.target;
              this.panel = PANEL_NONE;
              if (n !== null) {
                router.pushUrl({ url: 'pages/LocalCodePage', params: { 'path': n.path } });
              }
            })
          }
          this.actionLink(T('lf_rename'), false, () => {
            this.inputText = this.target !== null ? this.target.name : '';
            this.panel = PANEL_RENAME;
          })
          this.actionLink(T('delete'), true, () => {
            if (this.target !== null) {
              void this.remove(this.target);
            }
          })
        } else {
          Text(this.panel === PANEL_NEW_FILE ? T('lf_new_file') : (this.panel === PANEL_NEW_DIR ? T('lf_new_dir') :
            (this.panel === PANEL_RENAME ? T('lf_rename') : (this.panel === PANEL_DOWNLOAD ? T('lf_download') : T('lf_upload')))))
            .fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary')).width('100%')
          if (this.panel === PANEL_UPLOAD) {
            Text(TF('lf_upload_hint', this.target !== null ? this.target.name : '')).fontSize(FontSize.COMPACT)
              .fontColor($r('app.color.text_secondary')).width('100%').margin({ top: Space.S })
            WsChips({
              items: this.workspaces, selected: this.wsId, onPick: (id: string) => {
                this.wsId = id;
              }
            })
            TextInput({ text: this.subText, placeholder: T('lf_subdir_ph') })
              .height(Size.INLINE)
              .fontFamily(MONO_FONT)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .onChange((v: string) => {
                this.subText = v;
              })
          } else {
            if (this.panel === PANEL_DOWNLOAD) {
              Text(T('lf_download_hint')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary'))
                .width('100%').margin({ top: Space.S })
            }
            TextInput({ text: this.inputText, placeholder: this.panel === PANEL_DOWNLOAD ? '/home/you/project/build/app.zip' :
              T('lf_name_ph') })
              .height(Size.INLINE)
              .fontFamily(this.panel === PANEL_DOWNLOAD ? MONO_FONT : 'HarmonyOS Sans')
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .margin({ top: Space.M })
              .onChange((v: string) => {
                this.inputText = v;
              })
          }
          if (this.busyText) {
            Text(this.busyText).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_secondary')).width('100%')
              .margin({ top: Space.S })
          }
          Row({ space: Space.S }) {
            Blank()
            Button(T('cancel'))
              .fontSize(FontSize.ROW)
              .backgroundColor($r('app.color.field'))
              .fontColor($r('app.color.text_primary'))
              .onClick(() => {
                this.panel = PANEL_NONE;
              })
            Button(this.busyText ? T('working') : T('ok'))
              .fontSize(FontSize.ROW)
              .enabled(!this.busyText)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .onClick(() => {
                this.submitPanel();
              })
          }
          .width('100%')
          .margin({ top: Space.M })
        }
      }
      .padding(Space.L)
      .backgroundColor($r('app.color.surface_raised'))
      .borderRadius(Radius.SHEET)
      .width('90%')
      .onClick(() => {
        // 吞掉点击
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
    .onClick(() => {
      if (!this.busyText) {
        this.panel = PANEL_NONE;
      }
    })
  }

  @Builder
  editor() {
    Column() {
      PageHeader({
        title: this.editing !== null ? this.editing.name + (this.dirty ? ' •' : '') : '',
        subtitle: this.editing !== null ? this.editing.path : '',
        actionText: T('save'),
        onBack: () => {
          this.editing = null;
        },
        onAction: () => {
          this.saveEdit();
        }
      })
      Row({ space: Space.S }) {
        Text(T('lf_upload')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent'))
          .onClick(() => {
            void this.openHostPanel(PANEL_UPLOAD, this.editing);
          })
        Text(T('lf_export')).fontSize(FontSize.SECTION).fontColor($r('app.color.accent'))
          .onClick(() => {
            if (this.editing !== null) {
              void this.exportToPhone(this.editing);
            }
          })
      }
      .width('100%')
      .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
      TextArea({ text: this.editText })
        .layoutWeight(1)
        .fontSize(FontSize.CODE)
        .fontFamily(MONO_FONT)
        .backgroundColor($r('app.color.code_bg'))
        .borderRadius(Radius.CONTROL)
        .margin({ left: Space.S, right: Space.S, bottom: Space.S })
        .onChange((v: string) => {
          this.editText = v;
          this.dirty = true;
        })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg'))
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('nav_local_files'), subtitle: this.relDir(), actionText: T('lf_search_short'),
          onBack: () => {
            if (this.dir !== this.rootPath) {
              this.open(parentOf(this.dir));
            } else {
              router.back();
            }
          },
          onAction: () => {
            router.pushUrl({ url: 'pages/LocalCodePage', params: { 'path': this.dir } });
          }
        })
        Scroll() {
          Row() {
            ForEach(this.roots, (r: LocalRoot) => {
              Text(T(r.labelKey))
                .fontSize(FontSize.SECTION)
                .fontColor(r.path === this.rootPath ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
                .backgroundColor(r.path === this.rootPath ? $r('app.color.accent') : $r('app.color.field'))
                .borderRadius(Radius.CHIP)
                .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                .margin({ right: Space.S })
                .onClick(() => {
                  this.rootPath = r.path;
                  this.open(r.path);
                })
            }, (r: LocalRoot) => r.path + (r.path === this.rootPath))
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE, bottom: Space.S })
        Scroll() {
          Row({ space: Space.S }) {
            Button(T('lf_new_file')).fontSize(FontSize.SECTION).height(30)
              .backgroundColor($r('app.color.accent_surface')).fontColor($r('app.color.accent'))
              .onClick(() => {
                this.inputText = '';
                this.panel = PANEL_NEW_FILE;
              })
            Button(T('lf_new_dir')).fontSize(FontSize.SECTION).height(30)
              .backgroundColor($r('app.color.accent_surface')).fontColor($r('app.color.accent'))
              .onClick(() => {
                this.inputText = '';
                this.panel = PANEL_NEW_DIR;
              })
            Button(T('lf_import')).fontSize(FontSize.SECTION).height(30)
              .backgroundColor($r('app.color.accent_surface')).fontColor($r('app.color.accent'))
              .onClick(() => {
                void this.importFromPhone();
              })
            Button(T('lf_download')).fontSize(FontSize.SECTION).height(30)
              .backgroundColor($r('app.color.accent_surface')).fontColor($r('app.color.accent'))
              .opacity(this.paired ? 1 : 0.5)
              .onClick(() => {
                void this.openHostPanel(PANEL_DOWNLOAD, null);
              })
          }
          .padding({ left: Space.PAGE, right: Space.PAGE })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        if (this.busyText && this.panel === PANEL_NONE) {
          Text(this.busyText).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_secondary')).width('100%')
            .padding({ left: Space.PAGE, top: Space.XS })
        }
        if (this.errorText) {
          InfoBanner({ text: this.errorText, tone: 'error' })
        }
        if (this.nodes.length === 0 && !this.errorText) {
          EmptyState({ glyph: '▣', title: '', text: T('lf_empty') })
          Text(T('lf_sandbox_note')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
            .padding({ left: Space.XL, right: Space.XL }).textAlign(TextAlign.Center)
        } else {
          SectionTitle({ text: TF('lf_count', this.nodes.length) })
          List() {
            ForEach(this.nodes, (n: LocalNode) => {
              ListItem() {
                this.nodeRow(n)
              }
            }, (n: LocalNode) => n.path + ':' + n.size + ':' + n.mtime)
          }
          .layoutWeight(1)
          .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: 60, endMargin: Space.PAGE })
          .scrollBar(BarState.Off)
        }
      }
      .width('100%')
      .height('100%')
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
      })

      if (this.editing !== null) {
        this.editor()
      }
      if (this.panel) {
        this.sheet()
      }

      NavDrawerOverlay({
        current: 'pages/LocalFilesPage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
