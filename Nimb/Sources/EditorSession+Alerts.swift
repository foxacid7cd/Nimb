// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState
import UserNotifications

extension EditorSession {
  enum RecoveryChoice {
    case restart
    case close
  }

  func recoveryChoice(
    termination: Neovim.Termination? = nil,
    startupError: (any Error)? = nil,
  ) async
  -> RecoveryChoice {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = termination == nil
      ? "Neovim could not start"
      : "Neovim stopped unexpectedly"

    var details = ""
    if let termination {
      alert.informativeText =
        termination.reason == .exit
          ? "Neovim exited with status \(termination.status)."
          : "Neovim was terminated by signal \(termination.status)."
      details = termination.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
    } else if let startupError {
      alert.informativeText = "Nimb could not initialize its embedded Neovim process."
      details = dumped(startupError)
    }

    if !details.isEmpty {
      let textView = NSTextView(frame: .init(x: 0, y: 0, width: 480, height: 140))
      textView.string = details
      textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
      textView.isEditable = false
      textView.isSelectable = true
      let scrollView = NSScrollView(frame: textView.frame)
      scrollView.hasVerticalScroller = true
      scrollView.borderType = .bezelBorder
      scrollView.documentView = textView
      alert.accessoryView = scrollView
    }

    alert.addButton(withTitle: "Restart Neovim")
    alert.addButton(withTitle: delegate?.isOnlySession(self) == false ? "Close Window" : "Quit Nimb")

    let response: NSApplication.ModalResponse =
      if let window = windowController.window, window.isVisible {
        await withCheckedContinuation { continuation in
          alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
      } else {
        alert.runModal()
      }
    return response == .alertFirstButtonReturn ? .restart : .close
  }

  func showCriticalAlert(error: Error) async {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = "Something went wrong!"
    alert.informativeText = "Store state updates loop ended with uncaught error"
    alert.addButton(withTitle: "Details")
    alert.addButton(withTitle: "Close")
    await withCheckedContinuation { continuation in
      alert
        .beginSheetModal(
          for: windowController.window!,
        ) { response in
          switch response {
          case .alertFirstButtonReturn:
            let temporaryDirectoryURL = URL(
              fileURLWithPath: NSTemporaryDirectory(),
              isDirectory: true,
            )
            let logFileName =
              "Nimb-error-log-\(ProcessInfo().globallyUniqueString).txt"
            let temporaryFileURL = temporaryDirectoryURL
              .appending(component: logFileName)

            try! dumped(error).data(using: .utf8)!.write(
              to: temporaryFileURL,
              options: [],
            )
            NSWorkspace.shared.open(temporaryFileURL)

          default:
            break
          }

          continuation.resume(returning: ())
        }
    }
  }

  func show(alert: Alert) async {
    let appKitAlert = NSAlert()
    appKitAlert.alertStyle = .warning
    appKitAlert.messageText = alert.message
    appKitAlert.addButton(withTitle: "Close")
    windowController.showWindow()
    await appKitAlert.beginSheetModal(for: windowController.window!)
  }

  /// Only while Nimb is in the background, where Neovim's own message area
  /// cannot be seen.
  func post(_ notify: NimbNotify) {
    guard !NSApplication.shared.isActive else {
      return
    }
    let content = UNMutableNotificationContent()
    content.title = notify.title ?? "Neovim"
    content.body = notify.message
    switch notify.level {
    case 3:
      content.subtitle = "Warning"

    case 4...:
      content.subtitle = "Error"
      content.sound = .default

    default:
      break
    }
    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    Task {
      let center = UNUserNotificationCenter.current()
      do {
        if try await center.requestAuthorization(options: [.alert, .sound]) {
          try await center.add(request)
        }
      } catch {
        logger.error("Could not post a notification: \(error)")
      }
    }
  }
}
