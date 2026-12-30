// SPDX-License-Identifier: GPL-3.0-or-later
// TCP client for the NotifyLink Android bridge (127.0.0.1:8765).
// Protocol is the same JSON-lines protocol as the iDroid/iOS client:
//   {"auth":"1234"} first, then {"hello":1,...} back from Android.

import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { HistoryItem, WireMessage } from './Models';

export class BridgeClient {
  onState: ((state: string, detail: string) => void) | null = null;
  onNotification: ((item: HistoryItem) => void) | null = null;
  onLog: ((line: string) => void) | null = null;

  private tcp: socket.TCPSocket | null = null;
  private host: string = '127.0.0.1';
  private port: number = 8765;
  private token: string = '';
  private wanted: boolean = false;
  private gen: number = 0;
  private reconnectTimer: number = -1;
  private rxBytes: number[] = [];
  private decoder: util.TextDecoder;
  private seen: Set<string> = new Set<string>();
  private noticeId: number = 1000;

  constructor() {
    const options: util.TextDecoderOptions = {
      fatal: false,
      ignoreBOM: true
    };
    this.decoder = util.TextDecoder.create('utf-8', options);
  }

  /** Reuse the persisted history as the dedupe base so replay after reconnecting does not duplicate. */
  seedSeen(items: HistoryItem[]): void {
    for (let i = 0; i < items.length; i++) {
      this.remember(items[i].id);
    }
  }

  connect(host: string, port: number, token: string): void {
    this.host = host;
    this.port = port;
    this.token = token;
    this.wanted = true;
    this.cancelReconnect();
    this.gen++;
    this.closeSocket();
    this.tryConnect(this.gen);
  }

  disconnect(): void {
    this.wanted = false;
    this.cancelReconnect();
    this.gen++;
    this.closeSocket();
    this.report('disconnected', '已断开');
  }

  private report(state: string, detail: string): void {
    if (this.onState) {
      this.onState(state, detail);
    }
  }

  private log(line: string): void {
    if (this.onLog) {
      this.onLog(line);
    }
  }

  private async tryConnect(gen: number): Promise<void> {
    if (!this.wanted || gen !== this.gen) {
      return;
    }
    this.report('connecting', '正在连接 ' + this.host + ':' + this.port);
    this.log('连接 ' + this.host + ':' + this.port);

    const tcp: socket.TCPSocket = socket.constructTCPSocketInstance();
    this.tcp = tcp;
    tcp.on('message', (info: socket.SocketMessageInfo) => {
      if (gen !== this.gen) {
        return;
      }
      this.onData(new Uint8Array(info.message));
    });
    tcp.on('close', () => {
      this.handleDrop(gen, '连接已断开，3 秒后重连');
    });
    tcp.on('error', (err: BusinessError) => {
      const code: number = err && err.code !== undefined ? err.code : -1;
      const reason: string = err && err.message ? err.message : '未知错误';
      this.handleDrop(gen, this.describeConnectError(code, reason));
    });

    const address: socket.NetAddress = {
      address: this.host,
      port: this.port,
      family: 1
    };
    const options: socket.TCPConnectOptions = {
      address: address,
      timeout: 5000
    };
    try {
      await tcp.connect(options);
    } catch (err) {
      const e = err as BusinessError;
      const code: number = e && e.code !== undefined ? e.code : -1;
      const message: string = e && e.message ? e.message : '未知错误';
      this.handleDrop(gen, this.describeConnectError(code, message) + '，3 秒后重试');
      return;
    }
    if (!this.wanted || gen !== this.gen) {
      return;
    }

    this.report('connecting', '已连接，校验配对码…');
    await this.sendLine('{"auth":"' + this.token + '"}');
    await this.sendLine('{"hello":1,"client":"NotifyLinkHap/1.0"}');
    this.log('已发送配对码，等待 Android 校验');
  }

  private describeConnectError(code: number, message: string): string {
    const lower: string = message.toLowerCase();
    if (code === 2301111 || lower.indexOf('refused') >= 0) {
      return '连接被拒绝（' + code + '）：请确认 Android 端已点「启动桥接」，且 8765 没被占用';
    }
    if (code === 2303210) {
      return '连接超时（' + code + '）：Android 端通知桥可能没运行';
    }
    if (code === 2301001 || code === 201) {
      return '网络权限被拒绝（' + code + '）：请检查 HAP 的 INTERNET 权限';
    }
    return '连接失败（' + code + '）：' + message;
  }

  private handleDrop(gen: number, detail: string): void {
    if (gen !== this.gen) {
      return;
    }
    this.gen++;
    this.closeSocket();
    this.report('connecting', detail);
    this.log(detail);
    if (this.wanted) {
      this.scheduleReconnect();
    }
  }

  private scheduleReconnect(): void {
    this.cancelReconnect();
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (!this.wanted) {
        return;
      }
      this.gen++;
      this.tryConnect(this.gen);
    }, 3000);
  }

  private cancelReconnect(): void {
    if (this.reconnectTimer >= 0) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
  }

  private closeSocket(): void {
    const sock = this.tcp;
    this.tcp = null;
    if (sock) {
      sock.off('message');
      sock.off('close');
      sock.off('error');
      sock.close().catch((err: BusinessError) => {
        console.error('NotifyLink: close socket failed: ' + JSON.stringify(err));
      });
    }
    this.rxBytes = [];
  }

  private async sendLine(line: string): Promise<void> {
    const sock = this.tcp;
    if (!sock) {
      return;
    }
    const options: socket.TCPSendOptions = {
      data: line + '\n',
      encoding: 'utf-8'
    };
    try {
      await sock.send(options);
    } catch (err) {
      this.log('发送失败：' + JSON.stringify(err));
    }
  }

  private onData(chunk: Uint8Array): void {
    for (let i = 0; i < chunk.length; i++) {
      this.rxBytes.push(chunk[i]);
    }
    let newline: number = -1;
    do {
      newline = -1;
      for (let i = 0; i < this.rxBytes.length; i++) {
        if (this.rxBytes[i] === 10) {
          newline = i;
          break;
        }
      }
      if (newline >= 0) {
        const lineBytes: number[] = this.rxBytes.slice(0, newline);
        this.rxBytes.splice(0, newline + 1);
        if (lineBytes.length > 0) {
          const line: string = this.decoder.decodeToString(new Uint8Array(lineBytes));
          this.handleLine(line);
        }
      }
    } while (newline >= 0);

    if (this.rxBytes.length > 2097152) {
      this.rxBytes = [];
      this.log('接收缓冲超过 2 MB，已清空');
    }
  }

  private handleLine(line: string): void {
    let msg: WireMessage;
    try {
      msg = JSON.parse(line) as WireMessage;
    } catch (err) {
      this.log('忽略无法解析的行');
      return;
    }

    if (msg.hello !== undefined) {
      this.report('connected', '已连接，等待 Android 通知');
      this.log('配对校验通过');
      return;
    }
    if (msg.auth_denied !== undefined) {
      this.log('Android 拒绝了配对码');
      this.wanted = false;
      this.gen++;
      this.closeSocket();
      this.cancelReconnect();
      this.report('error', '配对码不正确，请检查 Android 端显示的 4 位配对码');
      return;
    }
    if (msg.ping !== undefined || msg.pkg_icon !== undefined || msg.png !== undefined ||
        msg.need_icon !== undefined) {
      return;
    }
    this.handleRemoteNotification(msg);
  }

  private handleRemoteNotification(msg: WireMessage): void {
    if (msg.pkg === undefined && msg.title === undefined && msg.text === undefined) {
      return;
    }
    const pkg: string = msg.pkg !== undefined ? msg.pkg : '';
    const appRaw: string = msg.app !== undefined ? msg.app : '';
    const app: string = appRaw.length > 0 ? appRaw : '通知';
    const title: string = msg.title !== undefined ? msg.title : '';
    const text: string = msg.text !== undefined ? msg.text : '';
    const time: number = msg.time !== undefined && msg.time > 0 ? msg.time : Date.now();
    const originalId: string = msg.id !== undefined && msg.id.length > 0 ? msg.id : '';
    const baseId: string = originalId.length > 0 ? originalId : (pkg + '|' + title + '|' + text);
    const key: string = baseId + '|' + time + '|' + title + '|' + text;
    if (this.seen.has(key)) {
      return;
    }
    this.remember(key);

    const item: HistoryItem = {
      id: key,
      pkg: pkg,
      app: app,
      title: title,
      text: text,
      time: time
    };
    this.log('收到 ' + app + (title.length > 0 ? ' · ' + title : ''));
    this.publish(item);
    if (this.onNotification) {
      this.onNotification(item);
    }
  }

  private remember(key: string): void {
    if (this.seen.size > 1000) {
      this.seen.clear();
    }
    this.seen.add(key);
  }

  private async publish(item: HistoryItem): Promise<void> {
    const title: string = item.title.length > 0 ? item.app + ' · ' + item.title : item.app;
    const text: string = item.text.length > 0 ? item.text : '（无正文）';
    const request: notificationManager.NotificationRequest = {
      id: this.noticeId,
      notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
      groupName: item.pkg.length > 0 ? item.pkg : 'notifylink',
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: title,
          text: text,
          additionalText: '通过通知桥转发'
        }
      }
    };
    this.noticeId++;
    if (this.noticeId > 100000) {
      this.noticeId = 1000;
    }
    try {
      await notificationManager.publish(request);
      this.log('已显示鸿蒙通知：' + title);
    } catch (err) {
      this.log('显示通知失败：' + JSON.stringify(err));
    }
  }
}
