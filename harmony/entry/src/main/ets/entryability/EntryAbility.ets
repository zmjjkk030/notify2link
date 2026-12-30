// SPDX-License-Identifier: GPL-3.0-or-later
import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';

export default class EntryAbility extends UIAbility {
  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err && err.code) {
        console.error('NotifyLink: loadContent failed: ' + JSON.stringify(err));
        return;
      }

      // Dark window background and matching system bars so the white strips around the app disappear.
      try {
        const mainWindow: window.Window = windowStage.getMainWindowSync();
        mainWindow.setWindowBackgroundColor('#0F1626');
        const bars: window.SystemBarProperties = {
          statusBarColor: '#0F1626',
          statusBarContentColor: '#FFFFFF',
          navigationBarColor: '#121A2B',
          navigationBarContentColor: '#FFFFFF'
        };
        mainWindow.setWindowSystemBarProperties(bars).catch((barErr: BusinessError) => {
          console.error('NotifyLink: setWindowSystemBarProperties failed: ' + JSON.stringify(barErr));
        });
      } catch (windowErr) {
        console.error('NotifyLink: window style failed: ' + JSON.stringify(windowErr));
      }

      // Make sure the "social communication" slot exists and ask the user for notification permission.
      notificationManager.addSlot(notificationManager.SlotType.SOCIAL_COMMUNICATION)
        .catch((slotErr: BusinessError) => {
          console.error('NotifyLink: addSlot failed: ' + JSON.stringify(slotErr));
        });
      notificationManager.requestEnableNotification(this.context)
        .catch((notifyErr: BusinessError) => {
          console.error('NotifyLink: requestEnableNotification failed: ' + JSON.stringify(notifyErr));
        });
    });
  }
}
