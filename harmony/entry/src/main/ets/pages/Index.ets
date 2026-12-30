// SPDX-License-Identifier: GPL-3.0-or-later
// NotifyLink HarmonyOS client (for Droidmony). This is the first, foreground-first MVP.

import { common } from '@kit.AbilityKit';
import { BridgeClient } from '../common/BridgeClient';
import { AppConfig, HistoryItem } from '../common/Models';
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

@Entry
@Component
struct Index {
  @State host: string = '127.0.0.1';
  @State portText: string = '8765';
  @State token: string = '';
  @State stateTitle: string = '未连接';
  @State stateDetail: string = '填写 4 位配对码后点「连接」';
  @State stateColor: string = '#FF6B6B';
  @State active: boolean = false;
  @State history: HistoryItem[] = [];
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
      const next: string[] = [formatClock(Date.now()) + '  ' + line];
      for (let i = 0; i < this.logs.length && i < 19; i++) {
        next.push(this.logs[i]);
      }
      this.logs = next;
    };
    this.bridge = client;
  }

  aboutToDisappear(): void {
    if (this.bridge) {
      this.bridge.disconnect();
      this.bridge = null;
    }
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
    Store.clearHistory(this.filesDir);
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Column({ space: 4 }) {
          Text('通知桥')
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text('Android → HarmonyOS 通知转发')
            .fontSize(13)
            .fontColor('#9AA7C0')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Column({ space: 6 }) {
          Row({ space: 8 }) {
            Text('●')
              .fontSize(14)
              .fontColor(this.stateColor)
            Text(this.stateTitle)
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.stateColor)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Text(this.stateDetail)
            .width('100%')
            .fontSize(13)
            .fontColor('#9AA7C0')
        }
        .width('100%')
        .padding(16)
        .backgroundColor('#1B2438')
        .borderRadius(16)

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
            .backgroundColor(this.active ? '#46536E' : '#3B6FF5')
            .onClick(() => {
              this.toggleConnection();
            })
        }
        .width('100%')
        .padding(16)
        .backgroundColor('#1B2438')
        .borderRadius(16)

        Column({ space: 6 }) {
          Text('怎么用')
            .width('100%')
            .fontSize(13)
            .fontColor('#9AA7C0')
          Text('1. Android 上安装 NotifyLink APK，启动桥接并复制 4 位配对码。\n' +
            '2. 在 Droidmony 的鸿蒙里打开「通知桥」，填写上面的配对码。\n' +
            '3. 点「连接」，状态变绿后即可收到通知。\n' +
            '4. 首次启动时请在系统弹窗中允许通知权限。')
            .width('100%')
            .fontSize(12)
            .fontColor('#9AA7C0')
            .lineHeight(18)
          Text('当前是前台原型：后台保活还在验证，离开本应用后可能收不到通知。')
            .width('100%')
            .fontSize(12)
            .fontColor('#FFB648')
            .lineHeight(18)
        }
        .width('100%')
        .padding(16)
        .backgroundColor('#1B2438')
        .borderRadius(16)

        Row() {
          Text('历史消息')
            .fontSize(18)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
          Text('清空')
            .fontSize(13)
            .fontColor('#7FA2FF')
            .onClick(() => {
              this.clearHistory();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .margin({ top: 6 })

        if (this.history.length === 0) {
          Text('还没有收到通知')
            .width('100%')
            .fontSize(13)
            .fontColor('#6F7E9A')
            .textAlign(TextAlign.Center)
            .padding({ top: 18, bottom: 18 })
        } else {
          ForEach(this.history, (item: HistoryItem) => {
            Row({ space: 10 }) {
              Text(item.app.length > 0 ? item.app.substring(0, 1) : '通')
                .width(38)
                .height(38)
                .textAlign(TextAlign.Center)
                .fontSize(18)
                .fontColor('#FFFFFF')
                .backgroundColor(appColor(item.app))
                .borderRadius(10)
              Column({ space: 3 }) {
                Text(item.title.length > 0 ? item.app + ' · ' + item.title : item.app)
                  .width('100%')
                  .fontSize(15)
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
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding(12)
            .backgroundColor('#1B2438')
            .borderRadius(14)
          }, (item: HistoryItem) => item.id)
        }

        if (this.logs.length > 0) {
          Column({ space: 6 }) {
            Text('诊断日志')
              .width('100%')
              .fontSize(13)
              .fontColor('#9AA7C0')
            Text(this.logs.join('\n'))
              .width('100%')
              .fontSize(11)
              .fontColor('#8FA0BD')
              .lineHeight(16)
          }
          .width('100%')
          .padding(14)
          .backgroundColor('#121A2B')
          .borderRadius(14)
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 32 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0F1626')
  }
}
