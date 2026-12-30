// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

extension ShellModel {
    /// Asks iOS for permission only when the user turns notifications on.
    public func setDelivery(_ mode: DeliveryMode) async {
        guard mode != alerts.mode else { return }
        if mode != .off, !(await askForAlerts()) {
            alert = ShellAlert(
                title: "Notifications are off",
                message: "Allow them for this app in the Settings of this iPhone first.")
            return
        }
        alerts.mode = mode
    }

    public func setAlertPreview(_ preview: PreviewMode) { alerts.preview = preview }
}
