// SPDX-License-Identifier: GPL-3.0-or-later
// Data shapes shared by the HarmonyOS client.

export interface AppConfig {
  host: string;
  port: number;
  token: string;
}

export interface HistoryItem {
  id: string;
  pkg: string;
  app: string;
  title: string;
  text: string;
  time: number;
}

/** One app's slice of the history, as shown in the grouped 历史 tab. */
export interface HistoryGroup {
  key: string;
  app: string;
  pkg: string;
  items: HistoryItem[];
  latest: number;
}

/**
 * Every line that can arrive from the Android bridge.
 * All fields are optional because one line only carries a few of them.
 */
export interface WireMessage {
  auth?: string;
  hello?: number;
  ping?: number;
  auth_denied?: number;
  need_icon?: string;
  pkg_icon?: string;
  png?: string;
  id?: string;
  pkg?: string;
  app?: string;
  title?: string;
  text?: string;
  time?: number;
}
