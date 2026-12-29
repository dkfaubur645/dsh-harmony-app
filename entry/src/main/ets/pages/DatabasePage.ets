/**
 * 数据库页（1.2.0，对齐安卓 1.1.15 DatabaseScreen）：连接列表 / 新增 / 删除、表清单、表结构、SQL 只读查询、CSV 导出。
 * 数据走宿主独立扩展 dsh-mobile-devtools（经 extension/data 转发，见 common/Devtools.ets）；
 * 宿主没装扩展（service-unknown）整页降级为安装说明，不崩。
 * 密码不经手机：新增连接只填 credentialRef（宿主凭据库里的引用名），宿主连接时自己取。
 */
import router from '@ohos.router';
import common from '@ohos.app.ability.common';
import promptAction from '@ohos.promptAction';
import { picker } from '@kit.CoreFileKit';
import fs from '@ohos.file.fs';
import { ApiClient } from '../common/ApiClient';
import { openClient } from '../common/ClientFactory';
import {
  connectionDetail, csvFileName, DbConnSpec, dbConnError, devCellText, DevtoolsApi, devErrText, devList,
  isDevtoolsMissing, resultColumns, resultRows, DbRow, toDbRows
} from '../common/Devtools';
import { jBool, jNum, jObj, jStr, jStrs } from '../common/Companion';
import { utf8Encode } from '../common/Bytes';
import { FontSize, MONO_FONT, Radius, Size, Space } from '../common/Design';
import { formatSize } from '../common/Util';
import { T, TF } from '../common/I18n';
import { EmptyState, InfoBanner, PageHeader, SectionTitle, Tag } from '../components/Ui';
import { DevtoolsMissing, LoadOrError } from '../components/DevKit';
import { NavDrawerOverlay } from '../components/NavDrawer';

const DB_TYPES: string[] = ['sqlite', 'mysql', 'postgres'];
const DB_TYPE_LABELS: string[] = ['SQLite', 'MySQL', 'PostgreSQL'];
const COL_W: number = 150;

@Entry
@Component
struct DatabasePage {
  @State showDrawer: boolean = false;
  @State loading: boolean = true;
  @State notInstalled: boolean = false;
  @State errorText: string = '';
  @State connections: Record<string, Object>[] = [];
  @State connId: string = '';
  @State tables: Record<string, Object>[] = [];
  @State tablesLoading: boolean = false;
  @State tablesError: string = '';
  @State table: string = '';
  @State columns: Record<string, Object>[] = [];
  @State schemaLoading: boolean = false;
  @State sql: string = '';
  @State limitText: string = '200';
  @State busy: boolean = false;
  @State queryError: string = '';
  @State resultCols: string[] = [];
  @State resultData: DbRow[] = [];
  @State truncated: boolean = false;
  @State hasResult: boolean = false;
  // 新增连接
  @State adding: boolean = false;
  @State fName: string = '';
  @State fType: string = 'sqlite';
  @State fPath: string = '';
  @State fHost: string = '';
  @State fPort: string = '';
  @State fDb: string = '';
  @State fUser: string = '';
  @State fRef: string = '';
  @State fError: string = '';
  private dev: DevtoolsApi | null = null;

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  async aboutToAppear(): Promise<void> {
    const client: ApiClient | null = await openClient(this.ctx());
    if (!client) {
      router.replaceUrl({ url: 'pages/PairPage' });
      return;
    }
    this.dev = new DevtoolsApi(client);
    await this.loadConnections();
  }

  private conn(): Record<string, Object> | null {
    for (const c of this.connections) {
      if (jStr(c, 'id') === this.connId) {
        return c;
      }
    }
    return null;
  }

  async loadConnections(): Promise<void> {
    if (!this.dev) {
      return;
    }
    this.loading = true;
    try {
      this.connections = devList(await this.dev.dbConnections(), ['connections', 'items']);
      this.notInstalled = false;
      this.errorText = '';
      if (!this.connId || this.conn() === null) {
        this.connId = this.connections.length > 0 ? jStr(this.connections[0], 'id') : '';
        this.table = '';
      }
      await this.loadTables();
    } catch (e) {
      this.notInstalled = isDevtoolsMissing(e as Object);
      this.errorText = devErrText(e as Object);
    } finally {
      this.loading = false;
    }
  }

  async loadTables(): Promise<void> {
    if (!this.dev || !this.connId) {
      this.tables = [];
      return;
    }
    const forId: string = this.connId;
    this.tablesLoading = true;
    this.tablesError = '';
    try {
      const r: Record<string, Object> = await this.dev.dbTables(forId);
      if (forId !== this.connId) {
        return;
      }
      let list: Record<string, Object>[] = devList(r, ['tables', 'items']);
      if (list.length === 0) {
        list = jStrs(r, 'tables').map((n: string) => {
          const o: Record<string, Object> = { 'name': n };
          return o;
        });
      }
      this.tables = list;
    } catch (e) {
      this.tablesError = devErrText(e as Object);
    } finally {
      this.tablesLoading = false;
    }
  }

  async pickTable(name: string): Promise<void> {
    if (!this.dev) {
      return;
    }
    this.table = name;
    this.sql = `SELECT * FROM ${name} LIMIT 100`;
    this.hasResult = false;
    this.queryError = '';
    this.columns = [];
    this.schemaLoading = true;
    try {
      const r: Record<string, Object> = await this.dev.dbSchema(this.connId, name);
      if (this.table === name) {
        this.columns = devList(r, ['columns', 'items']);
      }
    } catch (e) {
      promptAction.showToast({ message: devErrText(e as Object) });
    } finally {
      this.schemaLoading = false;
    }
  }

  async pickConn(id: string): Promise<void> {
    if (id === this.connId) {
      return;
    }
    this.connId = id;
    this.table = '';
    this.columns = [];
    this.hasResult = false;
    this.queryError = '';
    await this.loadTables();
  }

  private limit(): number {
    const n: number = Number(this.limitText.trim());
    if (isNaN(n) || n < 1) {
      return 200;
    }
    return Math.min(Math.floor(n), 1000);
  }

  async runQuery(): Promise<void> {
    if (!this.dev || !this.connId || this.busy) {
      return;
    }
    if (!this.sql.trim()) {
      promptAction.showToast({ message: T('db_enter_sql') });
      return;
    }
    this.busy = true;
    this.queryError = '';
    try {
      const r: Record<string, Object> = await this.dev.dbQuery(this.connId, this.sql.trim(), this.limit());
      this.resultCols = resultColumns(r);
      this.resultData = toDbRows(resultRows(r, this.resultCols));
      this.truncated = jBool(r, 'truncated');
      this.hasResult = true;
    } catch (e) {
      this.hasResult = false;
      this.queryError = devErrText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  async runExport(): Promise<void> {
    if (!this.dev || !this.connId || this.busy) {
      return;
    }
    if (!this.sql.trim()) {
      promptAction.showToast({ message: T('db_enter_sql') });
      return;
    }
    this.busy = true;
    try {
      const r: Record<string, Object> = await this.dev.dbExport(this.connId, this.sql.trim(), this.limit());
      const csv: string = jStr(r, 'csv');
      if (!csv) {
        promptAction.showToast({ message: T('db_no_csv') });
        return;
      }
      const name: string = csvFileName(jStr(this.conn(), 'name'));
      const bytes: Uint8Array = utf8Encode(csv);
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [name];
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(this.ctx());
      const uris: string[] = await documentPicker.save(options);
      if (!uris || uris.length === 0) {
        promptAction.showToast({ message: T('cancelled') });
        return;
      }
      const file: fs.File = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, bytes.buffer as ArrayBuffer);
      } finally {
        fs.closeSync(file);
      }
      promptAction.showToast({ message: TF('db_csv_saved', name, formatSize(bytes.length)) });
    } catch (e) {
      promptAction.showToast({ message: devErrText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  async deleteConn(c: Record<string, Object>): Promise<void> {
    if (!this.dev || this.busy) {
      return;
    }
    let ok: boolean = false;
    try {
      const res: promptAction.ShowDialogSuccessResponse = await promptAction.showDialog({
        title: T('db_delete_title'),
        message: T('db_delete_msg'),
        buttons: [{ text: T('cancel'), color: '#7A7D83' }, { text: T('delete'), color: '#B3261E' }]
      });
      ok = res.index === 1;
    } catch (e) {
      ok = false;
    }
    if (!ok) {
      return;
    }
    this.busy = true;
    try {
      await this.dev.dbConnectionDelete(jStr(c, 'id'));
      promptAction.showToast({ message: T('db_deleted') });
      if (this.connId === jStr(c, 'id')) {
        this.connId = '';
        this.table = '';
        this.hasResult = false;
      }
      await this.loadConnections();
    } catch (e) {
      promptAction.showToast({ message: devErrText(e as Object) });
    } finally {
      this.busy = false;
    }
  }

  private openAdd(): void {
    this.fName = '';
    this.fType = 'sqlite';
    this.fPath = '';
    this.fHost = '';
    this.fPort = '';
    this.fDb = '';
    this.fUser = '';
    this.fRef = '';
    this.fError = '';
    this.adding = true;
  }

  async submitAdd(): Promise<void> {
    if (!this.dev || this.busy) {
      return;
    }
    const port: number = this.fPort.trim() ? Number(this.fPort.trim()) : 0;
    const spec: DbConnSpec = {
      name: this.fName.trim(), type: this.fType, path: this.fPath, host: this.fHost,
      port: isNaN(port) ? 0 : port, database: this.fDb, user: this.fUser, credentialRef: this.fRef
    };
    const err: string = dbConnError(spec, this.fPort);
    if (err) {
      this.fError = T(err);
      return;
    }
    this.busy = true;
    try {
      const r: Record<string, Object> = await this.dev.dbConnectionCreate(spec);
      const newId: string = jStr(r, 'id') || jStr(jObj(r, 'connection'), 'id');
      this.adding = false;
      promptAction.showToast({ message: T('db_added') });
      if (newId) {
        this.connId = newId;
        this.table = '';
        this.hasResult = false;
      }
      await this.loadConnections();
    } catch (e) {
      this.fError = devErrText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  @Builder
  field(label: string, value: string, placeholder: string, onChange: (v: string) => void) {
    Text(label).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).width('100%').margin({ top: Space.S })
    TextInput({ text: value, placeholder: placeholder })
      .height(Size.INLINE)
      .fontSize(FontSize.ROW)
      .backgroundColor($r('app.color.field'))
      .borderRadius(Radius.CONTROL)
      .margin({ top: Space.XS })
      .onChange((v: string) => {
        onChange(v);
      })
  }

  @Builder
  addDialog() {
    Column() {
      Column() {
        Text(T('db_new_conn')).fontSize(FontSize.HEADER).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary')).width('100%')
        Scroll() {
          Column() {
            this.field(T('db_conn_name'), this.fName, T('db_conn_name_ph'), (v: string) => {
              this.fName = v;
            })
            Text(T('db_type')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary')).width('100%')
              .margin({ top: Space.S })
            Row() {
              ForEach(DB_TYPES, (t: string, i: number) => {
                Text(DB_TYPE_LABELS[i])
                  .fontSize(FontSize.SECTION)
                  .fontColor(this.fType === t ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
                  .backgroundColor(this.fType === t ? $r('app.color.accent') : $r('app.color.field'))
                  .borderRadius(Radius.CHIP)
                  .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                  .margin({ right: Space.S })
                  .onClick(() => {
                    this.fType = t;
                    if (!this.fPort || this.fPort === '3306' || this.fPort === '5432') {
                      this.fPort = t === 'mysql' ? '3306' : (t === 'postgres' ? '5432' : '');
                    }
                  })
              }, (t: string) => t)
            }
            .width('100%')
            .margin({ top: Space.XS })
            if (this.fType === 'sqlite') {
              this.field(T('db_sqlite_path'), this.fPath, '/home/you/data/app.db', (v: string) => {
                this.fPath = v;
              })
              Text(T('db_sqlite_hint')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
                .width('100%').margin({ top: Space.XS })
            } else {
              this.field(T('db_host'), this.fHost, '127.0.0.1', (v: string) => {
                this.fHost = v;
              })
              this.field(T('db_port'), this.fPort, '', (v: string) => {
                this.fPort = v;
              })
              this.field(T('db_database'), this.fDb, '', (v: string) => {
                this.fDb = v;
              })
              this.field(T('db_user'), this.fUser, '', (v: string) => {
                this.fUser = v;
              })
              this.field(T('db_cred_ref'), this.fRef, 'db-prod-readonly', (v: string) => {
                this.fRef = v;
              })
              Text(T('db_cred_hint')).fontSize(FontSize.CAPTION).fontColor($r('app.color.info'))
                .width('100%').margin({ top: Space.S })
            }
            if (this.fError) {
              Text(this.fError).fontSize(FontSize.SECTION).fontColor($r('app.color.danger')).width('100%')
                .margin({ top: Space.S })
            }
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 440 })
        .margin({ top: Space.S })
        Row({ space: Space.S }) {
          Blank()
          Button(T('cancel'))
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.field'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.adding = false;
            })
          Button(this.busy ? T('working') : T('add'))
            .fontSize(FontSize.ROW)
            .enabled(!this.busy)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              void this.submitAdd();
            })
        }
        .width('100%')
        .margin({ top: Space.M })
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
  }

  @Builder
  connRow(c: Record<string, Object>) {
    Row() {
      Column() {
        Row() {
          Text(jStr(c, 'name') || jStr(c, 'id'))
            .fontSize(FontSize.ROW)
            .fontWeight(jStr(c, 'id') === this.connId ? FontWeight.Medium : FontWeight.Normal)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Tag({ text: jStr(c, 'type') || '?' }).margin({ left: Space.S })
          if (jStr(c, 'id') === this.connId) {
            Text('✓').fontSize(FontSize.ROW).fontColor($r('app.color.accent')).margin({ left: Space.XS })
          }
        }
        Text(connectionDetail(c))
          .fontSize(FontSize.CAPTION)
          .fontFamily(MONO_FONT)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text(T('delete'))
        .fontSize(FontSize.SECTION)
        .fontColor($r('app.color.danger'))
        .padding(Space.S)
        .onClick(() => {
          void this.deleteConn(c);
        })
    }
    .width('100%')
    .padding({ left: Space.M, right: Space.S, top: Space.S, bottom: Space.S })
    .backgroundColor(jStr(c, 'id') === this.connId ? $r('app.color.accent_surface') : $r('app.color.surface_raised'))
    .borderRadius(Radius.ROW)
    .margin({ bottom: Space.XS })
    .onClick(() => {
      void this.pickConn(jStr(c, 'id'));
    })
  }

  @Builder
  resultTable() {
    Column() {
      SectionTitle({ text: this.truncated ? TF('db_result_truncated', this.resultData.length) : TF('db_result', this.resultData.length) })
      if (this.resultCols.length === 0 && this.resultData.length === 0) {
        Text(T('db_no_rows')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary')).width('100%')
          .padding({ left: Space.PAGE, right: Space.PAGE })
      } else {
        if (this.truncated) {
          InfoBanner({ text: T('db_truncated_hint'), tone: 'warn' })
        }
        Scroll() {
          Column() {
            Row() {
              ForEach(this.resultCols, (c: string, i: number) => {
                Text(c)
                  .width(COL_W)
                  .fontSize(FontSize.SECTION)
                  .fontWeight(FontWeight.Medium)
                  .fontFamily(MONO_FONT)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .padding(Space.S)
              }, (c: string, i: number) => i + ':' + c)
            }
            .backgroundColor($r('app.color.field'))
            ForEach(this.resultData, (row: DbRow, ri: number) => {
              Row() {
                ForEach(row.cells, (cell: string, ci: number) => {
                  Text(cell)
                    .width(COL_W)
                    .fontSize(FontSize.SECTION)
                    .fontFamily(MONO_FONT)
                    .fontColor(row.nulls[ci] ? $r('app.color.text_tertiary') : $r('app.color.text_primary'))
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .padding(Space.S)
                }, (cell: string, ci: number) => ri + ':' + ci + ':' + (row.nulls[ci] ? '\u0000' : cell))
              }
              .backgroundColor(ri % 2 === 0 ? $r('app.color.surface_raised') : $r('app.color.bg_subtle'))
            }, (row: DbRow, ri: number) => row.key)
          }
          .alignItems(HorizontalAlign.Start)
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Auto)
        .width('100%')
        .padding({ left: Space.PAGE, right: Space.PAGE })
      }
    }
    .width('100%')
  }

  @Builder
  mainContent() {
    Scroll() {
      Column() {
        SectionTitle({ text: TF('db_connections', this.connections.length) })
        Column() {
          ForEach(this.connections, (c: Record<string, Object>) => {
            this.connRow(c)
          }, (c: Record<string, Object>, i: number) => i + ':' + jStr(c, 'id') + ':' + (jStr(c, 'id') === this.connId))
        }
        .padding({ left: Space.PAGE, right: Space.PAGE })
        if (this.connId) {
          SectionTitle({ text: T('db_tables') })
          if (this.tablesLoading) {
            Text(T('db_loading_tables')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary'))
              .width('100%').padding({ left: Space.PAGE })
          } else if (this.tablesError) {
            InfoBanner({
              text: this.tablesError, tone: 'error', actionText: T('retry'), onAction: () => {
                void this.loadTables();
              }
            })
          } else if (this.tables.length === 0) {
            Text(T('db_no_tables')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary'))
              .width('100%').padding({ left: Space.PAGE, right: Space.PAGE })
          } else {
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.tables, (t: Record<string, Object>) => {
                Text(jStr(t, 'name') + (jNum(t, 'rowCount', -1) >= 0 ? ` · ${jNum(t, 'rowCount', 0)}` : ''))
                  .fontSize(FontSize.SECTION)
                  .fontFamily(MONO_FONT)
                  .fontColor(jStr(t, 'name') === this.table ? $r('app.color.text_on_accent') : $r('app.color.text_primary'))
                  .backgroundColor(jStr(t, 'name') === this.table ? $r('app.color.accent') : $r('app.color.field'))
                  .borderRadius(Radius.CHIP)
                  .padding({ left: Space.M, right: Space.M, top: 6, bottom: 6 })
                  .margin({ right: Space.S, bottom: Space.S })
                  .onClick(() => {
                    void this.pickTable(jStr(t, 'name'));
                  })
              }, (t: Record<string, Object>, i: number) => i + ':' + jStr(t, 'name') + (jStr(t, 'name') === this.table))
            }
            .padding({ left: Space.PAGE, right: Space.PAGE })
          }
          if (this.table) {
            SectionTitle({ text: TF('db_schema_of', this.table) })
            if (this.schemaLoading) {
              Text(T('db_loading_schema')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary'))
                .width('100%').padding({ left: Space.PAGE })
            } else if (this.columns.length === 0) {
              Text(T('db_no_columns')).fontSize(FontSize.COMPACT).fontColor($r('app.color.text_secondary'))
                .width('100%').padding({ left: Space.PAGE })
            } else {
              Column() {
                ForEach(this.columns, (col: Record<string, Object>) => {
                  Row() {
                    Text(jStr(col, 'name')).fontSize(FontSize.COMPACT).fontFamily(MONO_FONT)
                      .fontColor($r('app.color.text_primary')).layoutWeight(1).maxLines(1)
                    Text(jStr(col, 'type') || jStr(col, 'dataType')).fontSize(FontSize.CAPTION).fontFamily(MONO_FONT)
                      .fontColor($r('app.color.text_secondary'))
                    if (jBool(col, 'primaryKey') || jBool(col, 'pk')) {
                      Tag({ text: T('db_pk') }).margin({ left: Space.XS })
                    }
                    if (col['nullable'] === false || jBool(col, 'notNull')) {
                      Tag({ text: T('db_not_null') }).margin({ left: Space.XS })
                    }
                  }
                  .width('100%')
                  .padding({ top: 6, bottom: 6 })
                }, (col: Record<string, Object>, i: number) => i + ':' + jStr(col, 'name'))
              }
              .padding({ left: Space.PAGE, right: Space.PAGE })
            }
          }
          SectionTitle({ text: T('db_sql_query') })
          Column() {
            TextArea({ text: this.sql, placeholder: 'SELECT * FROM … LIMIT 100' })
              .height(110)
              .fontSize(FontSize.COMPACT)
              .fontFamily(MONO_FONT)
              .backgroundColor($r('app.color.field'))
              .borderRadius(Radius.CONTROL)
              .onChange((v: string) => {
                this.sql = v;
              })
            Row({ space: Space.S }) {
              Text(T('db_row_limit')).fontSize(FontSize.SECTION).fontColor($r('app.color.text_secondary'))
              TextInput({ text: this.limitText })
                .type(InputType.Number)
                .width(72)
                .height(Size.INLINE)
                .textAlign(TextAlign.Center)
                .backgroundColor($r('app.color.field'))
                .borderRadius(Radius.CONTROL)
                .onChange((v: string) => {
                  this.limitText = v;
                })
              Blank()
              Button(this.busy ? T('working') : T('db_run'))
                .fontSize(FontSize.COMPACT)
                .height(Size.INLINE)
                .enabled(!this.busy)
                .backgroundColor($r('app.color.accent'))
                .fontColor($r('app.color.text_on_accent'))
                .onClick(() => {
                  void this.runQuery();
                })
              Button(T('db_export_csv'))
                .fontSize(FontSize.COMPACT)
                .height(Size.INLINE)
                .enabled(!this.busy)
                .backgroundColor($r('app.color.accent_surface'))
                .fontColor($r('app.color.accent'))
                .onClick(() => {
                  void this.runExport();
                })
            }
            .width('100%')
            .margin({ top: Space.S })
            Text(T('db_readonly_hint')).fontSize(FontSize.CAPTION).fontColor($r('app.color.text_tertiary'))
              .width('100%').margin({ top: Space.XS })
          }
          .padding({ left: Space.PAGE, right: Space.PAGE })
          if (this.queryError) {
            InfoBanner({ text: this.queryError, tone: 'error' })
          }
          if (this.hasResult) {
            this.resultTable()
          }
        }
      }
      .width('100%')
      .padding({ bottom: Space.XXL })
    }
    .layoutWeight(1)
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          showMenu: true, onMenu: () => { this.showDrawer = true; },
          title: T('nav_database'), subtitle: jStr(this.conn(), 'name') || T('dev_via_devtools'),
          actionText: this.notInstalled ? T('refresh') : T('db_new_conn_short'),
          onBack: () => {
            router.back();
          },
          onAction: () => {
            if (this.notInstalled || this.errorText) {
              void this.loadConnections();
            } else {
              this.openAdd();
            }
          }
        })
        if (this.busy) {
          Progress({ value: 0, total: 100, type: ProgressType.Linear }).width('100%')
        }
        if (this.notInstalled) {
          Scroll() {
            DevtoolsMissing({
              onRetry: () => {
                void this.loadConnections();
              }
            })
          }
          .layoutWeight(1)
          .align(Alignment.Top)
        } else if (this.loading && this.connections.length === 0) {
          LoadOrError({ loading: true })
        } else if (this.errorText && this.connections.length === 0) {
          LoadOrError({
            loading: false, error: this.errorText, onRetry: () => {
              void this.loadConnections();
            }
          })
        } else if (this.connections.length === 0) {
          EmptyState({ glyph: '▤', title: T('db_empty_title'), text: T('db_empty_text') })
          Button(T('db_new_conn'))
            .fontSize(FontSize.ROW)
            .backgroundColor($r('app.color.accent'))
            .fontColor($r('app.color.text_on_accent'))
            .onClick(() => {
              this.openAdd();
            })
        } else {
          this.mainContent()
        }
      }
      .width('100%')
      .height('100%')
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: [[$r('app.color.bg'), 0.0], [$r('app.color.bg_end'), 1.0]]
      })

      if (this.adding) {
        this.addDialog()
      }

      NavDrawerOverlay({
        current: 'pages/DatabasePage',
        show: this.showDrawer,
        onClose: () => { this.showDrawer = false; }
      })
    }
    .width('100%')
    .height('100%')
  }
}
