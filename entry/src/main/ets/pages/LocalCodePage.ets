/**
 * 本地代码页（1.2.0，对齐安卓 1.1.15 LocalCodeScreen）：在手机本地目录（App 沙箱，见 LocalFs.ets）里全文搜索，
 * 点结果看带行号的只读预览并定位到那一行；可「在本地文件里编辑」。
 * 搜索有限额：最多扫 2000 个文件、单文件 1MB、最多 200 条结果，跳过 .git / node_modules 等目录。
 * 抽屉直达时先选根目录；从本地文件页「在此目录搜」带 path 进来。纯手机侧，不需要配对。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import {
  LocalHit, LocalRoot, localRoots, LocalSearchResult, readLocalText, searchLocalTree
} from '../common/LocalFs';
import { LOCAL_SEARCH_MAX_FILES, LOCAL_SEARCH_MAX_RESULTS } from '../common/Devtools';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { baseName } from '../common/Util';
import { T, TF } from '../common/I18n';
import { EmptyState, InfoBanner, PageHeader, SectionTitle } from '../components/Ui';
import { NavDrawerOverlay } from '../components/NavDrawer';

interface LocalCodeParams {
  path?: string;
}

const PREVIEW_MAX_LINES: number = 5000;

class PreviewLine {
  no: number = 0;
  text: string = '';

  constructor(no: number, text: string) {
    this.no = no;
    this.text = text;
  }
}

@Entry
@Component
struct LocalCodePage {
  @State showDrawer: boolean = false;
  @State roots: LocalRoot[] = [];
  @State root: string = '';
  @State query: string = '';
  @State searching: boolean = false;
  @State searched: boolean = false;
  @State scanned: number = 0;
  @State hits: LocalHit[] = [];
  @State truncated: boolean = false;
  @State errorText: string = '';
  // 预览
  @State previewPath: string = '';
  @State previewLines: PreviewLine[] = [];
  @State previewTotal: number = 0;
  @State highlight: number = 0;
  private scroller: ListScroller = new ListScroller();

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  aboutToAppear(): void {
    this.roots = localRoots(this.ctx());
    const params = router.getParams() as LocalCodeParams;
    this.root = params && params.path ? params.path : '';
  }

  onBackPress(): boolean {
    if (this.previewPath) {
      this.previewPath = '';
      return true;
    }
    return false;
  }

  async search(): Promise<void> {
    if (!this.root || this.searching) {
      return;
    }
    const q: string = this.query.trim();
    if (!q) {
      promptAction.showToast({ message: T('cs_enter_keyword') });
      return;
    }
    this.searching = true;
    this.searched = false;
    this.errorText = '';
    this.scanned = 0;
    this.hits = [];
    try {
      const r: LocalSearchResult = await searchLocalTree(this.root, q, (n: number) => {
        this.scanned = n;
      });
      this.hits = r.hits;
      this.scanned = r.scanned;
      this.truncated = r.truncated;
    } catch (e) {
      this.errorText = (e as Error).message;
    } finally {
      this.searched = true;
      this.searching = false;
    }
  }

  private openPreview(path: string, line: number): void {
    let text: string | null = null;
    try {
      text = readLocalText(path, 2 * 1024 * 1024);
    } catch (e) {
      text = null;
    }
    if (text === null) {
      promptAction.showToast({ message: T('lf_binary') });
      return;
    }
    const lines: string[] = text.split('\n');
    const out: PreviewLine[] = [];
    for (let i = 0; i < lines.length && i < PREVIEW_MAX_LINES; i++) {
      out.push(new PreviewLine(i + 1, lines[i]));
    }
    this.previewLines = out;
    this.previewTotal = lines.length;
    this.highlight = line;
    this.previewPath = path;
    if (line > 0) {
      setTimeout(() => {
        this.scroller.scrollToIndex(Math.max(0, line - 4), false, ScrollAlign.START);
      }, 60);
    }
  }

  @Builder
  rootPicker() {
    Scroll() {
      Column() {
        SectionTitle({ text: T('lc_pick_root') })
        ForEach(this.roots, (r: LocalRoot) => {
          Row() {
            Column() {
              Text(T(r.labelKey)).fontSize(FontSize.ROW).fontColor($r('app.color.text_primary'))
              Text(r.path).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT).fontColor($r('app.color.text_tertiary'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text('›').fontSize(22).fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
          .height(Size.ROW_DOUBLE)
          .padding({ left: Space.PAGE, right: Space.PAGE })
          .onClick(() => {
            this.root = r.path;
          })
        }, (r: LocalRoot) => r.path)
        Text(T('lc_root_note')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary')).width('100%')
          .padding({ left: Space.PAGE + Space.XS, right: Space.PAGE, top: Space.S })
      }
      .width('100%')
    }
    .layoutWeight(1)
    .align(Alignment.Top)
  }

  @Builder
  preview() {
    Column() {
      PageHeader({
        title: baseName(this.previewPath), subtitle: this.highlight > 0 ? TF('lc_lines_at', this.previewTotal, this.highlight) :
          TF('lc_lines', this.previewTotal),
        actionText: T('lc_edit'),
        onBack: () => {
          this.previewPath = '';
        },
        onAction: () => {
          const dir: string = this.previewPath.substring(0, this.previewPath.lastIndexOf('/'));
          router.pushUrl({ url: 'pages/LocalFilesPage', params: { 'dir': dir } });
        }
      })
      if (this.previewTotal > PREVIEW_MAX_LINES) {
        InfoBanner({ text: TF('lc_preview_cut', PREVIEW_MAX_LINES), tone: 'warn' })
      }
      List({ scroller: this.scroller }) {
        ForEach(this.previewLines, (l: PreviewLine) => {
          ListItem() {
            Row() {
              Text(String(l.no))
                .fontSize(FontSize.CAPTION)
                .fontFamily(MONO_FONT)
                .fontColor($r('app.color.text_tertiary'))
                .width(44)
                .textAlign(TextAlign.End)
                .padding({ right: Space.S })
              Text(l.text)
                .fontSize(FontSize.SECTION)
                .fontFamily(MONO_FONT)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)
                .copyOption(CopyOptions.LocalDevice)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
            .backgroundColor(l.no === this.highlight ? $r('app.color.accent_surface') : Color.Transparent)
          }
        }, (l: PreviewLine) => String(l.no) + (l.no === this.highlight))
      }
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .backgroundColor($r('app.color.code_bg'))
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
          title: T('nav_local_code'), subtitle: this.root ? this.root : T('lc_subtitle'),
          actionText: this.root ? T('lc_change_root') : '',
          onBack: () => {
            router.back();
          },
          onAction: () => {
            this.root = '';
            this.hits = [];
            this.searched = false;
          }
        })
        if (!this.root) {
          this.rootPicker()
        } else {
          Row({ space: Space.S }) {
            TextInput({ text: this.query, placeholder: T('lc_query_ph') })
              .layoutWeight(1)
              .height(Size.INLINE)
              .enterKeyType(EnterKeyType.Search)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .onChange((v: string) => {
                this.query = v;
              })
              .onSubmit(() => {
                void this.search();
              })
            Button(this.searching ? T('cs_searching') : T('search'))
              .fontSize(FontSize.COMPACT)
              .height(Size.INLINE)
              .enabled(!this.searching)
              .backgroundColor($r('app.color.accent'))
              .fontColor($r('app.color.text_on_accent'))
              .onClick(() => {
                void this.search();
              })
          }
          .width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })
          if (this.searching) {
            Text(TF('lc_scanned', this.scanned)).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_secondary'))
              .width('100%').padding({ left: Space.PAGE, top: Space.XS })
          }
          if (this.errorText) {
            InfoBanner({ text: this.errorText, tone: 'error' })
          }
          if (!this.searched) {
            EmptyState({ glyph: '⌕', title: '', text: TF('lc_intro', LOCAL_SEARCH_MAX_FILES, LOCAL_SEARCH_MAX_RESULTS) })
          } else if (this.hits.length === 0) {
            EmptyState({ glyph: '∅', title: T('cs_no_results'), text: TF('lc_no_results', this.query.trim()) })
          } else {
            SectionTitle({ text: this.truncated ? TF('lc_results_cut', this.hits.length, this.scanned) :
              TF('lc_results', this.hits.length, this.scanned) })
            List() {
              ForEach(this.hits, (h: LocalHit) => {
                ListItem() {
                  Column() {
                    Text(`${h.rel}:${h.line}`).fontSize(FontSize.SECTION).fontFamily(MONO_FONT)
                      .fontColor($r('app.color.accent')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                    Text(h.text.trim()).fontSize(FontSize.SECTION).fontFamily(MONO_FONT)
                      .fontColor($r('app.color.text_primary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%').margin({ top: 2 })
                  }
                  .padding({ left: Space.PAGE, right: Space.PAGE, top: Space.S, bottom: Space.S })
                  .onClick(() => {
                    this.openPreview(h.path, h.line);
                  })
                }
              }, (h: LocalHit, i: number) => i + ':' + h.path + ':' + h.line)
            }
            .layoutWeight(1)
            .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: Space.PAGE, endMargin: Space.PAGE })
            .scrollBar(BarState.Off)
          }
        }
      }
      .width('100%')
      .height('100%')
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
      })

      if (this.previewPath) {
        this.preview()
      }

      NavDrawerOverlay({
        current: 'pages/LocalCodePage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
