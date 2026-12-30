// SPDX-License-Identifier: GPL-3.0-or-later
// Small JSON files in the app sandbox. No database, no network.

import { fileIo } from '@kit.CoreFileKit';
import { AppConfig, HistoryItem } from './Models';

const CONFIG_FILE = 'config.json';
const HISTORY_FILE = 'history.json';

export class Store {
  static loadConfig(dir: string): AppConfig {
    const fallback: AppConfig = {
      host: '127.0.0.1',
      port: 8765,
      token: ''
    };
    try {
      const path = dir + '/' + CONFIG_FILE;
      if (!fileIo.accessSync(path)) {
        return fallback;
      }
      const parsed = JSON.parse(fileIo.readTextSync(path)) as AppConfig;
      const host: string = parsed.host && parsed.host.length > 0 ? parsed.host : fallback.host;
      const port: number = parsed.port && parsed.port > 0 ? parsed.port : fallback.port;
      const token: string = parsed.token ? parsed.token : '';
      return {
        host: host,
        port: port,
        token: token
      };
    } catch (err) {
      return fallback;
    }
  }

  static saveConfig(dir: string, cfg: AppConfig): void {
    Store.writeText(dir + '/' + CONFIG_FILE, JSON.stringify(cfg));
  }

  static loadHistory(dir: string): HistoryItem[] {
    try {
      const path = dir + '/' + HISTORY_FILE;
      if (!fileIo.accessSync(path)) {
        return [];
      }
      return JSON.parse(fileIo.readTextSync(path)) as HistoryItem[];
    } catch (err) {
      return [];
    }
  }

  static saveHistory(dir: string, items: HistoryItem[]): void {
    Store.writeText(dir + '/' + HISTORY_FILE, JSON.stringify(items));
  }

  static clearHistory(dir: string): void {
    Store.writeText(dir + '/' + HISTORY_FILE, '[]');
  }

  private static writeText(path: string, content: string): void {
    try {
      const file = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE);
      fileIo.writeSync(file.fd, content);
      fileIo.closeSync(file);
    } catch (err) {
      console.error('NotifyLink: write ' + path + ' failed: ' + JSON.stringify(err));
    }
  }
}
