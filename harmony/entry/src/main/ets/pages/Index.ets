// SPDX-License-Identifier: GPL-3.0-or-later
// NotifyLink HarmonyOS client (for Droidmony).
// Three bottom tabs: 连接 / 历史 / 说明.

import { common } from '@kit.AbilityKit';
import { BridgeClient } from '../common/BridgeClient';
import { AppConfig, HistoryGroup, HistoryItem } from '../common/Models';
import { Store } from '../common/Store';

function isFourDigits(value: string): boolean {
  if (value.length !== 4) {
    return false;
  }
  for (let i = 0; i < value.length; i++) {
    const code: number = value.charCodeAt(i);
    if (code < 48 || code > 57) {
      return false;
    }
  }
  return true;
}

function titleOf(state: string): string {
  if (state === 'connected') {
    return '已连接';
  }
  if (state === 'connecting') {
    return '连接中';
  }
  if (state === 'error') {
    return '连接失败';
  }
  return '未连接';
}

function colorOf(state: string): string {
  if (state === 'connected') {
    return '#2FBF7F';
  }
  if (state === 'connecting') {
    return '#FFB648';
  }
  return '#FF6B6B';
}

function twoDigits(value: number): string {
  return (value < 10 ? '0' : '') + value;
}

function formatClock(time: number): string {
  const date: Date = new Date(time);
  return date.getFullYear() + '-' + twoDigits(date.getMonth() + 1) + '-' + twoDigits(date.getDate()) +
    ' ' + twoDigits(date.getHours()) + ':' + twoDigits(date.getMinutes()) + ':' + twoDigits(date.getSeconds());
}

function formatShort(time: number): string {
  const date: Date = new Date(time);
  return twoDigits(date.getMonth() + 1) + '-' + twoDigits(date.getDate()) +
    ' ' + twoDigits(date.getHours()) + ':' + twoDigits(date.getMinutes());
}

function appColor(app: string): string {
  const palette: string[] = [
    '#3B6FF5', '#2FBF7F', '#FF8A3D', '#B56BFF', '#FF6B6B', '#1FB6C9', '#D9A62E'
  ];
  let sum: number = 0;
  for (let i = 0; i < app.length; i++) {
    sum += app.charCodeAt(i);
  }
  return palette[sum % palette.length];
}

function groupHistory(items: HistoryItem[]): HistoryGroup[] {
  const groups: HistoryGroup[] = [];
  for (let i = 0; i < items.length; i++) {
    const item: HistoryItem = items[i];
    const key: string = item.pkg.length > 0 ? item.pkg : ('app:' + item.app);
    let found: HistoryGroup | null = null;
    for (let j = 0; j < groups.length; j++) {
      if (groups[j].key === key) {
        found = groups[j];
        break;
      }
    }
    if (found === null) {
      const created: HistoryGroup = {
        key: key,
        app: item.app,
        pkg: item.pkg,
        items: [],
        latest: item.time
      };
      groups.push(created);
      found = created;
    }
    found.items.push(item);
    if (item.time > found.latest) {
      found.latest = item.time;
    }
  }
  return groups;
}

@Entry
@Component
struct Index {
  @State tab: number = 0;
  @State host: string = '127.0.0.1';
  @State portText: string = '8765';
  @State token: string = '';
  @State stateTitle: string = '未连接';
  @State stateDetail: string = '填写 4 位配对码后点「连接」';
  @State stateColor: string = '#FF6B6B';
  @State active: boolean = false;
  @State history: HistoryItem[] = [];
  @State expanded: string[] = [];
  @State logs: string[] = [];

  private bridge: BridgeClient | null = null;
  private filesDir: string = '';

  aboutToAppear(): void {
    const context = getContext(this) as common.UIAbilityContext;
    this.filesDir = context.filesDir;

    const cfg: AppConfig = Store.loadConfig(this.filesDir);
    this.host = cfg.host;
    this.portText = cfg.port.toString();
    this.token = cfg.token;
    this.history = Store.loadHistory(this.filesDir);

    const client: BridgeClient = new BridgeClient();
    client.seedSeen(this.history);
    client.onState = (state: string, detail: string): void => {
      this.stateTitle = titleOf(state);
      this.stateColor = colorOf(state);
      this.stateDetail = detail;
      this.active = state === 'connected' || state === 'connecting';
    };
    client.onNotification = (item: HistoryItem): void => {
      const next: HistoryItem[] = [item];
      for (let i = 0; i < this.history.length && i < 199; i++) {
        next.push(this.history[i]);
      }
      this.history = next;
      Store.saveHistory(this.filesDir, next);
    };
    client.onLog = (line: string): void => {
      this.appendLog(line);
    };
    this.bridge = client;
  }

  aboutToDisappear(): void {
    if (this.bridge) {
      this.bridge.disconnect();
      this.bridge = null;
    }
  }

  private appendLog(line: string): void {
    const next: string[] = [formatClock(Date.now()) + '  ' + line];
    for (let i = 0; i < this.logs.length && i < 19; i++) {
      next.push(this.logs[i]);
    }
    this.logs = next;
  }

  private setError(message: string): void {
    this.stateTitle = '无法连接';
    this.stateColor = '#FF6B6B';
    this.stateDetail = message;
    this.active = false;
  }

  private toggleConnection(): void {
    const client = this.bridge;
    if (!client) {
      return;
    }
    if (this.active) {
      client.disconnect();
      return;
    }
    const host: string = this.host.trim();
    const port: number = parseInt(this.portText.trim());
    const token: string = this.token.trim();
    if (host.length === 0) {
      this.setError('请填写宿主地址，默认 127.0.0.1');
      return;
    }
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      this.setError('端口应在 1–65535 之间');
      return;
    }
    if (!isFourDigits(token)) {
      this.setError('配对码应为 Android 端显示的 4 位数字');
      return;
    }
    this.token = token;
    const cfg: AppConfig = {
      host: host,
      port: port,
      token: token
    };
    Store.saveConfig(this.filesDir, cfg);
    this.active = true;
    client.connect(host, port, token);
  }

  private clearHistory(): void {
    this.history = [];
    this.expanded = [];
    Store.clearHistory(this.filesDir);
  }

  private isExpanded(key: string): boolean {
    for (let i = 0; i < this.expanded.length; i++) {
      if (this.expanded[i] === key) {
        return true;
      }
    }
    return false;
  }

  private toggleGroup(key: string): void {
    const next: string[] = [];
    let found: boolean = false;
    for (let i = 0; i < this.expanded.length; i++) {
      if (this.expanded[i] === key) {
        found = true;
      } else {
        next.push(this.expanded[i]);
      }
    }
    if (!found) {
      next.push(key);
    }
    this.expanded = next;
  }

  @Builder
  tabItem(index: number, label: string, iconOn: Resource, iconOff: Resource) {
    Column({ space: 2 }) {
      Row() {
        Image(this.tab === index ? iconOn : iconOff)
          .width(24)
          .height(24)
          .objectFit(ImageFit.Contain)
      }
      .width(46)
      .height(30)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.tab === index ? '#1D2A4A' : '#00000000')
      .borderRadius(15)

      Text(label)
        .fontSize(11)
        .fontColor(this.tab === index ? '#7FA2FF' : '#7C8AA5')
    }
    .width('100%')
    .height(58)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.tab = index;
    })
  }

  @Builder
  bottomBar() {
    Column() {
      Row()
        .width('100%')
        .height(1)
        .backgroundColor('#1E2A42')
      Row() {
        this.tabItem(0, '连接', $r('app.media.tab_link_on'), $r('app.media.tab_link_off'))
        this.tabItem(1, '历史', $r('app.media.tab_history_on'), $r('app.media.tab_history_off'))
        this.tabItem(2, '说明', $r('app.media.tab_info_on'), $r('app.media.tab_info_off'))
      }
      .width('100%')
      .height(58)
    }
    .width('100%')
    .backgroundColor('#121A2B')
  }

  @Builder
  connectionPage() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Image($r('app.media.icon'))
          .width(46)
          .height(46)
          .borderRadius(12)
          .objectFit(ImageFit.Contain)
        Column({ space: 2 }) {
          Text('通知桥')
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text('Android → HarmonyOS 通知转发')
            .fontSize(12)
            .fontColor('#8FA0BD')
        }
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text('●')
            .fontSize(14)
            .fontColor(this.stateColor)
          Text(this.stateTitle)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.stateColor)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(this.stateDetail)
          .width('100%')
          .fontSize(13)
          .fontColor('#9AA7C0')
          .lineHeight(18)
      }
      .width('100%')
      .padding(16)
      .backgroundColor('#1B2438')
      .borderRadius(16)
      .borderColor('#2A3650')
      .borderWidth(1)

      Column({ space: 10 }) {
        Text('连接设置')
          .width('100%')
          .fontSize(13)
          .fontColor('#9AA7C0')

        Text('宿主地址')
          .width('100%')
          .fontSize(12)
          .fontColor('#6F7E9A')
        TextInput({ text: this.host, placeholder: '127.0.0.1' })
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontColor('#FFFFFF')
          .placeholderColor('#6F7E9A')
          .backgroundColor('#0F1626')
          .borderRadius(10)
          .borderColor('#2A3650')
          .borderWidth(1)
          .enabled(!this.active)
          .onChange((value: string) => {
            this.host = value;
          })

        Row({ space: 10 }) {
          Column({ space: 4 }) {
            Text('端口')
              .width('100%')
              .fontSize(12)
              .fontColor('#6F7E9A')
            TextInput({ text: this.portText, placeholder: '8765' })
              .width('100%')
              .height(44)
              .type(InputType.Number)
              .maxLength(5)
              .fontSize(15)
              .fontColor('#FFFFFF')
              .placeholderColor('#6F7E9A')
              .backgroundColor('#0F1626')
              .borderRadius(10)
              .borderColor('#2A3650')
              .borderWidth(1)
              .enabled(!this.active)
              .onChange((value: string) => {
                this.portText = value;
              })
          }
          .layoutWeight(1)

          Column({ space: 4 }) {
            Text('4 位配对码')
              .width('100%')
              .fontSize(12)
              .fontColor('#6F7E9A')
            TextInput({ text: this.token, placeholder: '在 Android 端复制' })
              .width('100%')
              .height(44)
              .type(InputType.Number)
              .maxLength(4)
              .fontSize(15)
              .fontColor('#FFFFFF')
              .placeholderColor('#6F7E9A')
              .backgroundColor('#0F1626')
              .borderRadius(10)
              .borderColor('#2A3650')
              .borderWidth(1)
              .enabled(!this.active)
              .onChange((value: string) => {
                this.token = value;
              })
          }
          .layoutWeight(2)
        }
        .width('100%')

        Button(this.active ? '断开连接' : '连接')
          .width('100%')
          .height(46)
          .fontSize(16)
          .backgroundColor(this.active ? '#3B4A66' : '#3B6FF5')
          .onClick(() => {
            this.toggleConnection();
          })
      }
      .width('100%')
      .padding(16)
      .backgroundColor('#1B2438')
      .borderRadius(16)
      .borderColor('#2A3650')
      .borderWidth(1)

      Column({ space: 8 }) {
        Text('诊断日志')
          .width('100%')
          .fontSize(13)
          .fontColor('#9AA7C0')
        if (this.logs.length === 0) {
          Text('暂无日志')
            .width('100%')
            .fontSize(12)
            .fontColor('#6F7E9A')
        } else {
          Text(this.logs.join('\n'))
            .width('100%')
            .fontSize(11)
            .fontColor('#8FA0BD')
            .lineHeight(16)
        }
      }
      .width('100%')
      .padding(14)
      .backgroundColor('#121A2B')
      .borderRadius(16)
      .borderColor('#24314A')
      .borderWidth(1)

      Text('当前为前台原型：后台保活尚未实现，离开本应用后可能收不到通知。')
        .width('100%')
        .fontSize(12)
        .fontColor('#FFB648')
        .lineHeight(18)
        .padding({ left: 4, right: 4 })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 16 })
  }

  @Builder
  historyPage() {
    Column({ space: 12 }) {
      Row() {
        Column({ space: 2 }) {
          Text('历史消息')
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text('按来源 App 分组 · 共 ' + this.history.length + ' 条 · 最多 200 条')
            .fontSize(12)
            .fontColor('#8FA0BD')
        }
        .alignItems(HorizontalAlign.Start)

        Text('清空')
          .fontSize(13)
          .fontColor('#7FA2FF')
          .onClick(() => {
            this.clearHistory();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(VerticalAlign.Bottom)

      if (this.history.length === 0) {
        Column({ space: 10 }) {
          Text('通')
            .width(56)
            .height(56)
            .textAlign(TextAlign.Center)
            .fontSize(22)
            .fontColor('#7FA2FF')
            .backgroundColor('#1D2A4A')
            .borderRadius(16)
          Text('还没有收到通知')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#C7D0E0')
          Text('Android 端有通知后会出现在这里')
            .fontSize(12)
            .fontColor('#6F7E9A')
        }
        .width('100%')
        .padding({ top: 48, bottom: 48 })
        .alignItems(HorizontalAlign.Center)
      } else {
        ForEach(groupHistory(this.history), (group: HistoryGroup) => {
          Column({ space: 8 }) {
            Row({ space: 10 }) {
              Text(group.app.length > 0 ? group.app.substring(0, 1) : '通')
                .width(38)
                .height(38)
                .textAlign(TextAlign.Center)
                .fontSize(18)
                .fontColor('#FFFFFF')
                .backgroundColor(appColor(group.app))
                .borderRadius(10)
              Column({ space: 2 }) {
                Text(group.app)
                  .width('100%')
                  .fontSize(16)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#FFFFFF')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(group.items.length + ' 条 · ' + formatShort(group.latest))
                  .width('100%')
                  .fontSize(11)
                  .fontColor('#8FA0BD')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              Text(this.isExpanded(group.key) ? '▴' : '▾')
                .fontSize(14)
                .fontColor('#7FA2FF')
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              this.toggleGroup(group.key);
            })

            if (this.isExpanded(group.key)) {
              ForEach(group.items, (item: HistoryItem) => {
                Column({ space: 3 }) {
                  Text(item.title.length > 0 ? item.title : '（无标题）')
                    .width('100%')
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#FFFFFF')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(item.text.length > 0 ? item.text : '（无正文）')
                    .width('100%')
                    .fontSize(13)
                    .fontColor('#C7D0E0')
                    .maxLines(3)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(formatClock(item.time))
                    .width('100%')
                    .fontSize(11)
                    .fontColor('#6F7E9A')
                }
                .width('100%')
                .padding({ left: 48, top: 6 })
              }, (item: HistoryItem) => item.id)
            }
          }
          .width('100%')
          .padding(12)
          .backgroundColor('#1B2438')
          .borderRadius(16)
          .borderColor('#2A3650')
          .borderWidth(1)
        }, (group: HistoryGroup) => group.key)
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 16 })
  }

  @Builder
  helpPage() {
    Column({ space: 12 }) {
      Column({ space: 2 }) {
        Text('说明')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
        Text('连接、权限与当前限制')
          .fontSize(12)
          .fontColor('#8FA0BD')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 8 }) {
        Text('使用步骤')
          .width('100%')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
        Text('1. Android 手机上安装 NotifyLink APK，点「启动桥接」并复制 4 位配对码。\n' +
          '2. 在 Droidmony 的鸿蒙里打开「通知桥」，把配对码填到「连接」页。\n' +
          '3. 点「连接」，状态变绿后即可收到通知。\n' +
          '4. 首次启动请在系统弹窗中允许通知权限；不弹时去系统设置里为本应用打开通知。')
          .width('100%')
          .fontSize(12)
          .fontColor('#9AA7C0')
          .lineHeight(19)
      }
      .width('100%')
      .padding(16)
      .backgroundColor('#1B2438')
      .borderRadius(16)
      .borderColor('#2A3650')
      .borderWidth(1)

      Column({ space: 8 }) {
        Text('工作原理')
          .width('100%')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
        Text('两端都在同一台手机上。Android 端的通知桥只监听 127.0.0.1:8765，'
          + '鸿蒙端通过 Droidmony 的宿主 socket 回环直接连接它，不经过任何服务器，也不需要局域网。')
          .width('100%')
          .fontSize(12)
          .fontColor('#9AA7C0')
          .lineHeight(19)
      }
      .width('100%')
      .padding(16)
      .backgroundColor('#1B2438')
      .borderRadius(16)
      .borderColor('#2A3650')
      .borderWidth(1)

      Column({ space: 8 }) {
        Text('当前限制')
          .width('100%')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
        Text('· 目前是前台原型，后台保活尚未实现；离开本应用后可能收不到通知。\n' +
          '· 通知标题为「来源 App · 原标题」，正文为消息内容。\n' +
          '· 来源 App 图标暂未接入鸿蒙系统通知；历史列表按来源 App 分组，用首字母色块代替图标。\n' +
          '· 4 位配对码只用于防误连，并不是加密。')
          .width('100%')
          .fontSize(12)
          .fontColor('#9AA7C0')
          .lineHeight(19)
      }
      .width('100%')
      .padding(16)
      .backgroundColor('#1B2438')
      .borderRadius(16)
      .borderColor('#2A3650')
      .borderWidth(1)

      Text('NotifyLink HarmonyOS 1.1.0')
        .width('100%')
        .fontSize(11)
        .fontColor('#5F6E88')
        .textAlign(TextAlign.Center)
        .margin({ top: 6, bottom: 6 })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 16 })
  }

  build() {
    Column() {
      if (this.tab === 0) {
        Scroll() {
          this.connectionPage()
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor('#0F1626')
        .scrollBar(BarState.Off)
      } else if (this.tab === 1) {
        Scroll() {
          this.historyPage()
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor('#0F1626')
        .scrollBar(BarState.Off)
      } else {
        Scroll() {
          this.helpPage()
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor('#0F1626')
        .scrollBar(BarState.Off)
      }
      this.bottomBar()
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0F1626')
  }
}
